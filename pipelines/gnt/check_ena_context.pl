#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";

use EFI::Database;
use EFI::Database::Util;
use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(
    EX_OK
    EX_USAGE
    EX_NOINPUT
    EX_TEMPFAIL
    EX_EFI_NO_GENOMIC_CONTEXT
    EX_EFI_INVALID_SSN
);
use EFI::Options;
use EFI::Sequence::Type qw(:types);
use EFI::SSN::Util::ID qw(parse_metanode_map_file);

my $NO_CONTEXT_MSG =
    "None of the sequences in your SSN have linear genomic neighborhood context in the ENA database " .
    "(typical of eukaryotic proteins or unclustered singletons). " .
    "EFI-GNT requires prokaryotic or fungal sequences with ENA genomic context.";

run_cli(sub {
    my $optParser = new EFI::Options(
        app_name => $0,
        desc     => "Pre-flight check verifying SSN structure and ENA genomic context availability",
    );

    $optParser->addOption("edgelist=s", 1, "path to edgelist file from ssn_to_id_list.pl", OPT_FILE);
    $optParser->addOption("index-seqid-map=s", 1, "path to index-seqid map file from ssn_to_id_list.pl", OPT_FILE);
    $optParser->addOption("seqid-source-map=s", 0, "path to metanode-to-UniProt map file", OPT_FILE);
    $optParser->addOption("config=s", 1, "path to efi.config file", OPT_FILE);
    $optParser->addOption("db-name=s", 1, "EFI database name or SQLite path");
    $optParser->addOption("require-clusters", 0, "require at least one edge / multi-node cluster in SSN");

    if (not $optParser->parseOptions() or $optParser->wantHelp()) {
        if ($optParser->wantHelp()) {
            print $optParser->printHelp();
            exit(EX_OK);
        }
        print STDERR $optParser->printHelp();
        exit(EX_USAGE);
    }

    my $opts = $optParser->getOptions();

    # 1. Read SSN node IDs from index-seqid-map
    open my $ifh, "<", $opts->{index_seqid_map} or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read index-seqid map '$opts->{index_seqid_map}': $!",
    );
    my %nodeIds;
    while (my $line = <$ifh>) {
        $line =~ s/[\r\n]+$//;
        next if $line =~ /^\s*$/;
        my @parts = split /\t/, $line;
        next unless @parts >= 2 && $parts[0] =~ /^\d+$/;
        my $seqId = $parts[1];
        $seqId =~ s/:\d+:\d+$//;
        $nodeIds{$seqId} = 1 if length($seqId);
    }
    close $ifh;

    if (!keys %nodeIds) {
        EFI::Exception->throw(
            code         => EX_EFI_INVALID_SSN,
            message      => "Input SSN contains 0 nodes.",
            user_message => "Your input SSN contains 0 nodes. Please verify that the uploaded file is a valid Sequence Similarity Network.",
        );
    }

    # 2. When --require-clusters is set (GNT), verify at least one edge exists (not all singletons)
    if ($opts->{require_clusters}) {
        open my $efh, "<", $opts->{edgelist} or EFI::Exception->throw(
            code    => EX_NOINPUT,
            message => "Unable to read edgelist file '$opts->{edgelist}': $!",
        );
        my $edgeCount = 0;
        while (my $line = <$efh>) {
            $line =~ s/[\r\n]+$//;
            if ($line =~ /^\s*\d+\s+\d+/) {
                $edgeCount++;
                last;
            }
        }
        close $efh;

        if ($edgeCount == 0) {
            my $msg = "Your input SSN contains no multi-node clusters (all nodes are singletons). " .
                      "EFI-GNT requires an SSN with at least one multi-node cluster.";
            EFI::Exception->throw(
                code         => EX_EFI_INVALID_SSN,
                message      => $msg,
                user_message => $msg,
            );
        }
    }

    # 3. Expand metanode IDs (UniRef/RepNode) to UniProt accessions when metanode map is present
    my %uniprotIds;
    if ($opts->{seqid_source_map} && -s $opts->{seqid_source_map}) {
        my ($seqVersion, $metaMap) = parse_metanode_map_file($opts->{seqid_source_map});
        if ($seqVersion && $seqVersion ne SEQ_UNIPROT && $metaMap && keys %$metaMap) {
            for my $metaId (keys %$metaMap) {
                for my $uid (@{ $metaMap->{$metaId} }) {
                    my $clean = $uid;
                    $clean =~ s/:\d+:\d+$//;
                    $uniprotIds{$clean} = 1 if length($clean);
                }
            }
        }
    }
    if (!keys %uniprotIds) {
        %uniprotIds = %nodeIds;
    }

    # 4. Fast batch query against ENA table
    my $db = new EFI::Database(config => $opts->{config}, db_name => $opts->{db_name});
    my $dbh = $db->getHandle();
    if (not $dbh) {
        EFI::Exception->throw(
            code    => EX_TEMPFAIL,
            message => "Error connecting to database '$opts->{db_name}': " . ($db->getError() // "Unknown database error"),
        );
    }

    my @ids = keys %uniprotIds;
    my $dbUtil = new EFI::Database::Util(dbh => $dbh);
    my $matched = $dbUtil->batchRetrieveIds(\@ids, "SELECT DISTINCT AC FROM ena WHERE AC IN (<IDS>)", "AC");
    my $numMatched = scalar keys %$matched;

    if ($numMatched == 0) {
        EFI::Exception->throw(
            code         => EX_EFI_NO_GENOMIC_CONTEXT,
            message      => $NO_CONTEXT_MSG,
            user_message => $NO_CONTEXT_MSG,
        );
    }

    print "ENA pre-flight check passed: $numMatched of " . scalar(@ids) . " UniProt ID(s) found in ENA.\n";
});
