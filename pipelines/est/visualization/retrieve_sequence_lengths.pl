
use strict;
use warnings;

use FindBin;

use DBI;
use FindBin;
use lib "$FindBin::Bin/../../../lib";

use EFI::Annotations::Fields qw(FIELD_SEQ_LEN_KEY);
use EFI::Database;
use EFI::Database::Util;
use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_NOINPUT EX_UNAVAILABLE EX_CANTCREAT EX_IOERR EX_TEMPFAIL);
use EFI::Options;
use EFI::Sequence::Collection;
use EFI::Sequence::Type qw(get_sequence_type is_unknown_sequence strip_domain :types);


run_cli(sub {
    # Exits if help is requested or errors are encountered
    my $opts = validateAndProcessOptions();


    my $efiDb = new EFI::Database(config => $opts->{config}, db_name => $opts->{db_name});
    my $dbh = $efiDb->getHandle();
    if (not $dbh) {
        EFI::Exception->throw(
            code    => $efiDb->getErrorCode(),
            message => "Error connecting to database '$opts->{db_name}': " . $efiDb->getError(),
        );
    }
    my $lookupUtil = new EFI::Database::Util(dbh => $dbh);


    my $ids = new EFI::Sequence::Collection();
    $ids->load($opts->{sequence_metadata}, $opts->{accession_table});

    my @tableIds = $ids->getAllSequenceIds();

    my $fastaLengths = {};
    if ($opts->{fasta_lengths_parquet}) {
        $fastaLengths = parseFastaLengths($opts->{fasta_lengths_parquet});
    }


    # Save the length from the actual FASTA file used in the computation.  This takes care of domains.
    open my $flfh, ">", $opts->{fasta_lengths} or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to fasta lengths file '$opts->{fasta_lengths}': $!",
    );

    foreach my $accession (keys %$fastaLengths) {
        $flfh->print(join("\t", $accession, $fastaLengths->{$accession}), "\n");
    }

    close $flfh;


    # Save the UniProt lengths
    open my $fh, ">", $opts->{uniprot_lengths} or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to merged lengths file '$opts->{uniprot_lengths}': $!",
    );

    my $sqlPattern = "SELECT accession, " . FIELD_SEQ_LEN_KEY . " FROM annotations WHERE accession IN (<IDS>)";
    my $idCol = "accession";
    my $matched = $lookupUtil->batchRetrieveIds(\@tableIds, $sqlPattern, $idCol);

    foreach my $id (@tableIds) {
        if (exists $matched->{$id}) {
            $fh->print(join("\t", $id, $matched->{$id}->{&FIELD_SEQ_LEN_KEY}), "\n");
        }
    }

    foreach my $accession (keys %$fastaLengths) {
        if (is_unknown_sequence($accession)) {
            $fh->print(join("\t", $accession, $fastaLengths->{$accession}), "\n");
        }
    }

    $fh->close();


    $dbh->disconnect();
});


sub parseFastaLengths {
    my $parquetFile = shift;

    if (not -f $parquetFile) {
        EFI::Exception->throw(
            code    => EX_NOINPUT,
            message => "FASTA lengths Parquet file '$parquetFile' does not exist",
        );
    }

    my @duckdbArgs = (
        "duckdb", "-csv", "-noheader", "-c",
        "SELECT seqid, sequence_length FROM read_parquet('$parquetFile')",
    );

    open my $reader, "-|", @duckdbArgs or EFI::Exception->throw(
        code    => EX_UNAVAILABLE,
        message => "Failed to execute duckdb command: $!",
    );

    my $lengths = {};
    while (my $line = <$reader>) {
        chomp $line;
        my ($seqid, $seqlen) = split(m/,/, $line, 2);
        next if not defined $seqid or not defined $seqlen;
        $lengths->{$seqid} = $seqlen;
    }

    my $closed = close($reader);
    my $status = $?;
    if (!$closed || $status != 0) {
        my $rc = $status >> 8;
        my $code = ($status == -1 || $rc == 127) ? EX_UNAVAILABLE : EX_IOERR;
        EFI::Exception->throw(
            code    => $code,
            message => "duckdb failed reading '$parquetFile' (exit $rc)",
        );
    }

    return $lengths;
}


sub validateAndProcessOptions {

    my $optParser = new EFI::Options(app_name => $0, desc => "Loads sequence lengths from all input sources as well as UniProt IDs in UniRef clusters, and saves to a tab-separated file for use in a future step in the pipeline.");

    $optParser->addOption("fasta-lengths-parquet=s", 0, "path to a parquet file mapping FASTA sequence ID to sequence length", OPT_FILE);
    $optParser->addOption("sequence-metadata=s", 1, "path to the input file containing the sequence metadata", OPT_FILE);
    $optParser->addOption("accession-table=s", 1, "path to the input file that contains UniRef and UniProt accession IDs", OPT_FILE);
    $optParser->addOption("uniprot-lengths=s", 1, "path to an output file containing a mapping of all UniProt sequence IDs and lengths, including UniRef expanded to UniProt", OPT_FILE);
    $optParser->addOption("fasta-lengths=s", 1, "path to an output file containing a mapping of domain sequence IDs to sequence length", OPT_FILE);
    $optParser->addOption("config=s", 1, "path to EFI database configuration file", OPT_FILE);
    $optParser->addOption("db-name=s", 1, "EFI database name, or path to EFI SQLite database file");

    if (not $optParser->parseOptions() or $optParser->wantHelp()) {
        if ($optParser->wantHelp()) {
            print $optParser->printHelp();
            exit(EX_OK);
        }
        print STDERR $optParser->printHelp();
        exit(EX_USAGE);
    }

    return $optParser->getOptions();
}


