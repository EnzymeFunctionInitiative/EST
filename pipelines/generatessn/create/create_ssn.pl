
use strict;
use warnings;

use FindBin;

use lib "$FindBin::Bin/../../../lib";

use EFI::Annotations::Fields qw(:annotations);
use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_NOINPUT EX_EFI_MAX_EDGES_EXCEEDED);
use EFI::Util::CdHit::Parser qw(parse_cdhit_clstr);
use EFI::Options;
use EFI::Sequence::Collection;
use EFI::Sequence::Type qw(strip_domain get_sequence_type);
use EFI::SSN::XgmmlWriter;
use EFI::Util::FASTA qw(read_fasta_file);
use EFI::Util::FileStats qw(save_stats);

# If the user doesn't provide a --max-edges argument, then use this default
use constant DEFAULT_MAX_EDGES => 200000000;



run_cli(sub {
    # Exits if help is requested or errors are encountered
    my $opts = validateAndProcessOptions();


    my ($status, $seqType, $numEdges) = validateInputBlast($opts->{blast}, $opts->{max_edges});
    if (!$status) {
        my $msg = "Unable to create SSN: BLAST file size ($numEdges edges) exceeds the maximum number of edges ($opts->{max_edges}). Please increase the alignment score threshold and resubmit.";
        EFI::Exception->throw(
            code         => EX_EFI_MAX_EDGES_EXCEEDED,
            message      => $msg,
            user_message => $msg,
        );
    }


    my $title = $opts->{title} // "Sequence Similarity Network";
    my $dbVersion = $opts->{db_version} // 0;

    my $inputIds = new EFI::Sequence::Collection();
    $inputIds->load($opts->{metadata});

    my $sequences = read_fasta_file($opts->{fasta});

    my $connectivity = loadConnectivity($opts->{nc_map});

    my $edgeGenerator = loadEdges($opts->{blast});

    # If this argument is present, then we create a RepNode network
    if ($opts->{repnode_cdhit}) {
        my $cdhitClusters = parse_cdhit_clstr($opts->{repnode_cdhit});

        # Merge IDs in the CD-HIT clusters into single nodes; this updates the data structures rather
        # than creating new ones
        updateForRepnode($inputIds, $sequences, $connectivity, $cdhitClusters);
    }


    my $writer = new EFI::SSN::XgmmlWriter(output_file => $opts->{output}, use_min_edge_attr => $opts->{use_min_edge_attr}, db_version => $dbVersion, seq_type => $seqType);
    $writer->write($inputIds, $sequences, $connectivity, $title, $edgeGenerator, $opts->{repnode_cdhit} ? 1 : 0);


    my $stats = { file_stats => $writer->getStats() };
    save_stats($opts->{stats}, $stats) if $opts->{stats};
});












sub updateForRepnode {
    my $inputIds = shift;
    my $sequences = shift;
    my $connectivity = shift;
    my $clusters = shift;

    foreach my $clusterId (keys %$clusters) {
        my $clusterNodeId = strip_domain($clusters->{$clusterId}->{representative});
        my @allClusterMembers = @{ $clusters->{$clusterId}->{members} };
        my @clusterMembers = grep { strip_domain($_) ne $clusterNodeId } @allClusterMembers;
        my @metaMembers = map { strip_domain($_) } @clusterMembers;

        # Update the collection to merge IDs and node attributes into a single cluster
        $inputIds->mergeSequences($clusterNodeId, @metaMembers);

        foreach my $id (@clusterMembers) {
            delete $sequences->{$id};
            delete $connectivity->{$id};
        }

        my $mergedSeq = $inputIds->getSequence($clusterNodeId);
        $mergedSeq->setAttribute(FIELD_REPNODE_IDS, @allClusterMembers);
        $mergedSeq->setAttribute(FIELD_REPNODE_SIZE, scalar @allClusterMembers);
    }
}


sub validateAndProcessOptions {
    my $optParser = new EFI::Options(app_name => $0, desc => "Organizes the IDs in the input cluster map file into files by cluster");

    $optParser->addOption("blast=s", 1, "path to file containing BLAST all-by-all results", OPT_FILE);
    $optParser->addOption("fasta=s", 1, "path to file containing FASTA sequences used in BLAST", OPT_FILE);
    $optParser->addOption("metadata=s", 1, "path to file containing sequence metadata", OPT_FILE);
    $optParser->addOption("output=s", 1, "path to output file");
    $optParser->addOption("title=s", 0, "SSN title");
    $optParser->addOption("max-edges=i", 0, "maximum number of edges to write to file; exits with error if number of edges exceeds this value");
    $optParser->addOption("db-version=s", 0, "EFI database version");
    $optParser->addOption("use-min-edge-attr", 0, "only use the minimum number of edge attributes required; makes file size smaller");
    $optParser->addOption("nc-map=s", 0, "path to a network connectivity map file");
    $optParser->addOption("stats=s", 0, "path to file to output SSN statistics to");
    $optParser->addOption("repnode-cdhit=s", 0, "path to file containing CD-HIT clusters; including this will output a repnode network", OPT_FILE);

    if (not $optParser->parseOptions() or $optParser->wantHelp()) {
        if ($optParser->wantHelp()) {
            print $optParser->printHelp();
            exit(EX_OK);
        }
        print STDERR $optParser->printHelp();
        exit(EX_USAGE);
    }

    my $opts = $optParser->getOptions();

    $opts->{max_edges} = DEFAULT_MAX_EDGES if not defined $opts->{max_edges};

    return $opts;
}



#
# loadEdges
#
# Creates a generator function that returns edge data every time it is called.
#
# Parameters:
#    $inputBlast - path to input BLAST file from all-by-all
#
# Returns:
#    A "generator" function that yields edge data every time it is called.  The data returned
#    by the iterator contains a hash ref of edge data (source, target, pid, ascore, alen).  The
#    return value is undef when the end of the file is reached
#
# Notes:
#
# An edge consists of a source (the BLAST query ID, qid), target (the BLAST source ID, sid), an
# alignment score (ascore), percent identity (pid), and alignment length (alen).
#
sub loadEdges {
    my $inputBlast = shift;

    open my $bfh, "<", $inputBlast or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Could not open BLAST file '$inputBlast': $!",
    );

    return sub {
        my $line = <$bfh>;
        return if not $line;

        chomp $line;

        my ($qid, $sid, $pid, $alen, $bitscore, $qlen, $slen, $alignmentScore) = split(/\t/, $line);

        return {
            source => $qid,
            target => $sid,
            pid => $pid,
            ascore => $alignmentScore,
            alen => $alen,
        };
    }
}


#
# loadConnectivity
#
# Loads the neighborhood connectivity data.
#
# Parameters:
#    $ncMapFile - path to file containing sequence ID, neighborhood connectivity (NC) value, and
#        color of the node as computed by the NC tool
#
# Returns:
#    hash ref mapping ID to NC and color; empty hash if file doesn't exist or is not specified
#
sub loadConnectivity {
    my $ncMapFile = shift;

    my $connectivity = {};

    return $connectivity if not $ncMapFile or not -f $ncMapFile;

    open my $fh, "<", $ncMapFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Could not open neighborhood connectivity map file '$ncMapFile': $!",
    );
    while (my $line = <$fh>) {
        chomp($line);
        my ($id, $nc, $color) = split(m/\t/, $line);
        $connectivity->{$id} = {nc => $nc, color => $color};
    }
    close $fh;

    return $connectivity;
}


#
# validateInputBlast
#
# Verify that the number of edges (i.e. the number of results from the all-by-all BLAST) is within
# an acceptable range.  A zero value indicates an unlimited amount of edges are permitted.
#
# Parameters:
#    $inputBlast - path to results from all-by-all BLAST
#    $maxEdges - maximum number of edges to use
#
# Returns:
#    1 if number of edges is valid, 0 otherwise
#    sequence type (e.g. family domain or full)
#    number of edges in the BLAST file (computed using the Linux 'wc' command)
#
sub validateInputBlast {
    my $inputBlast = shift;
    my $maxEdges = shift;

    # Grab first line and count edges directly in Perl (avoiding unchecked wc -l shell backticks)
    open my $fh, "<", $inputBlast or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read input BLAST file '$inputBlast': $!",
    );
    my $line = "";
    my $numEdges = 0;
    while (my $cur = <$fh>) {
        $numEdges++;
        if (not $line and $cur =~ /\S/) {
            $line = $cur;
        }
        last if not $maxEdges and $line;
    }
    close $fh;

    # File was empty
    return (1, undef, 0) if not $line;

    my ($sid, $qid, @p) = split(m/\t/, $line);
    my $seqType = get_sequence_type($sid);

    # No limit
    return (1, $seqType, 0) if not $maxEdges;

    if ($numEdges > $maxEdges) {
        # Too many edges
        return (0, $seqType, $numEdges);
    } else {
        # Acceptable number
        return (1, $seqType, $numEdges);
    }
}


